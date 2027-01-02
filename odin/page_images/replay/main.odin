package main

// Real Odin replay of odin/page_images/images.qnt ITF traces.
//
// Inputs come only from the decoded action fields (op, page, generation id, lease slot,
// publication kind, token, width). Every transition runs through the PUBLIC deck, page
// source, lease and cancel-token operations of odin/page_images and odin/page. Nothing from
// the expected state is ever copied into the implementation or into an observation.
//
// Observations, compared with the trace after init and after every step:
//   status and pixel presence of the operation, the generation read from a lease,
//   metadata (has_ocr) and the current layer's generation per page while the deck is open,
//   the content of every held lease (text, word ranges, boxes) against the content
//   function of the generation the trace says it holds, every token's cancellation flag,
//   the set of live and reclaimed publication ids derived from the per-publication
//   allocation tracker, and the open flag.
//
// Reclamation is observed through the allocator passed to deck_open: every publication
// attempt runs under a fresh serial, each successful allocation is tagged by address,
// serial and size, frees are attributed to the original serial, unknown or duplicate frees
// are counted as bad frees, and a generation counts as reclaimed once its serial has no
// live allocations after having had some.
//
// ITF, input, token, result and tracker storage live on separate allocators.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import pi ".."
import "../../page"
import fx "../fixtures"
import q "../../../vendor/raven/quint-odin"

PAGES :: 2
SLOTS :: 3
TOKS :: 4

// ---------------------------------------------------------------------------
// Per-serial tracking allocator

Serial_Stats :: struct {
	allocs, frees, live_allocs, live_bytes, freed_bytes: int,
}

Live_Entry :: struct {
	serial, size: int,
}

Tracker :: struct {
	backing:       runtime.Allocator,
	live:          map[rawptr]Live_Entry,
	stats:         map[int]Serial_Stats,
	cur_serial:    int,
	fail_next:     bool,
	injected:      bool,
	bad_frees:     int,
}

tracker_record :: proc(t: ^Tracker, p: rawptr, size, serial: int) {
	t.live[p] = Live_Entry{serial, size}
	s := t.stats[serial]
	s.allocs += 1
	s.live_allocs += 1
	s.live_bytes += size
	t.stats[serial] = s
}

tracker_forget :: proc(t: ^Tracker, p: rawptr) -> (Live_Entry, bool) {
	e, ok := t.live[p]
	if !ok {
		t.bad_frees += 1
		return {}, false
	}
	delete_key(&t.live, p)
	s := t.stats[e.serial]
	s.frees += 1
	s.live_allocs -= 1
	s.live_bytes -= e.size
	s.freed_bytes += e.size
	t.stats[e.serial] = s
	return e, true
}

tracker_proc :: proc(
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
	t := (^Tracker)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if t.fail_next {
			t.fail_next = false
			t.injected = true
			return nil, .Out_Of_Memory
		}
		p, err := t.backing.procedure(t.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == .None && size > 0 {
			tracker_record(t, raw_data(p), size, t.cur_serial)
		}
		return p, err
	case .Free:
		if old_memory == nil {
			return nil, .None
		}
		if _, ok := tracker_forget(t, old_memory); !ok {
			return nil, .None // never forward an unknown free
		}
		return t.backing.procedure(t.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		if t.fail_next {
			t.fail_next = false
			t.injected = true
			return nil, .Out_Of_Memory
		}
		serial := t.cur_serial
		if old_memory != nil {
			if e, ok := t.live[old_memory]; ok {
				serial = e.serial
			}
		}
		p, err := t.backing.procedure(t.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == .None {
			if old_memory != nil {
				tracker_forget(t, old_memory)
			}
			if size > 0 {
				tracker_record(t, raw_data(p), size, serial)
			}
		}
		return p, err
	case .Query_Features:
		set := (^runtime.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
		}
		return nil, nil
	}
	return nil, .Mode_Not_Implemented
}

// ---------------------------------------------------------------------------
// Typed action and expected state

Action :: struct {
	op:   string,
	page: int,
	gen:  int,
	slot: int,
	kind: string,
	tok:  int,
	w:    int,
}

Expected :: struct {
	open:     bool,
	cur:      [PAGES]int,
	meta:     [PAGES]bool,
	alive:    []int,
	reclaimed: []int,
	leases:   [SLOTS][2]int, // gen, page
	toks:     []int,
	tok_next: int,
	status:   string,
	out_px:   bool,
	out_read: int,
}

Held :: struct {
	lease: page.Text_Layer_Lease,
	held:  bool,
	gen:   int, // generation decoded from the lease content at acquisition (-1 if none)
}

// One per-serial reclamation check made after a step. expected is what the invariant
// demands; actual is what the tracker reports. All checks are compared after every step.
Check :: struct {
	rule:     string,
	field:    string,
	serial:   int,
	expected: int,
	actual:   int,
}

State :: struct {
	started:   bool,
	dir:       string,
	paths:     [PAGES]string,
	tracker:   Tracker,
	deck:      pi.Deck,
	open:      bool,
	held:      [SLOTS]Held,
	tokens:    [TOKS]page.Cancel_Token,
	tok_count: int,
	status:    string,
	out_px:    bool,
	out_read:  int,
	published: map[int]bool, // publication ids that have been successfully attached
	// Replay-side bookkeeping derived from the actions and from observations of leases; it
	// is never read from the expected state.
	cur:       [PAGES]int, // generation of each page's current slot (0 = none)
	surv:      map[int]Serial_Stats, // each publication's stats right after its successful attach
	broken:    map[int]bool, // serials whose live storage deviated from surv while referenced
	checks:    [dynamic]Check, // reclamation checks of the step just applied
}

// ---------------------------------------------------------------------------
// Generation content: text, word span and box all depend on the generation id

gen_text :: proc(g: int) -> string {
	return fmt.tprintf("g%d:猫", g)
}

gen_word_start :: proc(g: int) -> uint {
	return uint(len(fmt.tprintf("g%d:", g)))
}

gen_rect :: proc(g: int) -> page.Norm_Rect {
	return page.Norm_Rect{u16(100 * g), 1000, u16(100 * g + 500), 2000}
}

// The view for one generation; storage lives in the caller's arrays.
gen_view :: proc(g: int, words: ^[1]pi.Ocr_Word, blocks: ^[1]pi.Ocr_Block) -> pi.Ocr_View {
	words[0] = pi.Ocr_Word {
		text = "猫",
		rect = gen_rect(g),
	}
	blocks[0] = pi.Ocr_Block {
		text  = gen_text(g),
		words = words[:],
	}
	return pi.Ocr_View{page_width = 12, page_height = 16, blocks = blocks[:]}
}

// Generation encoded in an actual lease, or -1 when the layout is not the content of any
// generation. Reads the lease only.
observed_gen :: proc(l: page.Text_Layer_Lease) -> int {
	if len(l.layer.blocks) != 1 {
		return -1
	}
	text := l.layer.blocks[0].text
	if len(text) < 3 || text[0] != 'g' {
		return -1
	}
	n := 0
	i := 1
	for i < len(text) && text[i] >= '0' && text[i] <= '9' {
		n = n * 10 + int(text[i] - '0')
		i += 1
	}
	if i == 1 || n > 1000 {
		return -1
	}
	return n
}

// Compare an actual lease with the content function of the generation the trace names.
lease_matches :: proc(l: page.Text_Layer_Lease, g: int) -> bool {
	if len(l.layer.blocks) != 1 {
		return false
	}
	b := l.layer.blocks[0]
	if b.text != gen_text(g) || len(b.words) != 1 {
		return false
	}
	w := b.words[0]
	return w.start == gen_word_start(g) && w.end == gen_word_start(g) + 3 && w.rect == gen_rect(g)
}

// ---------------------------------------------------------------------------
// Decoding

get_int :: proc(r: q.Record, name: string) -> (result: int, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_int(v, int)
}

get_str :: proc(r: q.Record, name: string, a: mem.Allocator) -> (result: string, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	s := q.expect_string(v) or_return
	return fmt.aprintf("%s", s, allocator = a), {}
}

get_int_set :: proc(r: q.Record, name: string, a: mem.Allocator) -> (result: []int, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	s := q.expect_set(v) or_return
	out := make([]int, len(s), a)
	for item, i in s {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, {}
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (act: Action, err: q.Decode_Error) {
	act.op = get_str(row, "op", a) or_return
	act.page = get_int(row, "in_page") or_return
	act.gen = get_int(row, "in_gen") or_return
	act.slot = get_int(row, "in_slot") or_return
	act.kind = get_str(row, "in_kind", a) or_return
	act.tok = get_int(row, "in_tok") or_return
	act.w = get_int(row, "in_w") or_return
	return act, {}
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	ov := q.require_field(row, "open") or_return
	e.open = q.expect_bool(ov) or_return
	cur_v := q.require_field(row, "cur") or_return
	cur_m := q.expect_map(cur_v) or_return
	for ent in cur_m {
		k := q.expect_int(ent.key, int) or_return
		if k < 0 || k >= PAGES {
			return {}, q.Decode_Fault{.Overflow, "cur index", 0}
		}
		e.cur[k] = q.expect_int(ent.value, int) or_return
	}
	meta_v := q.require_field(row, "meta") or_return
	meta_m := q.expect_map(meta_v) or_return
	for ent in meta_m {
		k := q.expect_int(ent.key, int) or_return
		if k < 0 || k >= PAGES {
			return {}, q.Decode_Fault{.Overflow, "meta index", 0}
		}
		e.meta[k] = q.expect_bool(ent.value) or_return
	}
	e.alive = get_int_set(row, "alive", a) or_return
	e.reclaimed = get_int_set(row, "reclaimed", a) or_return
	e.toks = get_int_set(row, "toks", a) or_return
	e.tok_next = get_int(row, "tok_next") or_return
	lv := q.require_field(row, "leases") or_return
	lm := q.expect_map(lv) or_return
	for ent in lm {
		k := q.expect_int(ent.key, int) or_return
		if k < 0 || k >= SLOTS {
			return {}, q.Decode_Fault{.Overflow, "lease index", 0}
		}
		rec := q.expect_record(ent.value) or_return
		e.leases[k][0] = get_int(rec, "gen") or_return
		e.leases[k][1] = get_int(rec, "page") or_return
	}
	e.status = get_str(row, "status", a) or_return
	pv := q.require_field(row, "out_px") or_return
	e.out_px = q.expect_bool(pv) or_return
	e.out_read = get_int(row, "out_read") or_return
	return e, {}
}

// ---------------------------------------------------------------------------
// Applying inputs to the production code

reset_state :: proc(s: ^State) {
	s^ = {}
}

status_of :: proc(e: pi.Error) -> string {
	if e.res == .Out_Of_Memory {
		return "oom"
	}
	if e.res != .None {
		return "resource"
	}
	switch e.status {
	case .None:
		return "ok"
	case .Geometry, .Confidence, .Schema, .Invalid_UTF8:
		return "invalid"
	case .Invalid_Deck, .Bad_Page, .Dimension_Mismatch, .Invalid_Path, .IO, .Not_Regular, .File_Changed, .Unsupported_Type, .Invalid_Image, .Version:
		return "other"
	}
	return "other"
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	reset_state(s)
	s.started = true
	s.tracker.backing = runtime.heap_allocator()
	s.tracker.live = make(map[rawptr]Live_Entry, 64, runtime.heap_allocator())
	s.tracker.stats = make(map[int]Serial_Stats, 16, runtime.heap_allocator())
	s.published = make(map[int]bool, 16, runtime.heap_allocator())
	s.surv = make(map[int]Serial_Stats, 16, runtime.heap_allocator())
	s.broken = make(map[int]bool, 16, runtime.heap_allocator())
	s.checks = make([dynamic]Check, 0, 64, runtime.heap_allocator())
	dir, dir_err := os.make_directory_temp(fx.env("PAGE_IMAGES_TMP"), "pi-replay-", context.allocator)
	if dir_err != nil {
		return false
	}
	s.dir = dir
	png := fx.png_solid(12, 16, 12, 34, 56, 255)
	defer delete(png)
	for i in 0 ..< PAGES {
		s.paths[i] = fmt.aprintf("%s/p%d.png", s.dir, i)
		if !fx.write_file(s.paths[i], png) {
			return false
		}
	}
	alloc := runtime.Allocator {
		procedure = tracker_proc,
		data      = &s.tracker,
	}
	s.tracker.cur_serial = 0
	deck, err := pi.deck_open(s.paths[:], alloc)
	if err.status != .None || err.res != .None {
		return false
	}
	s.deck = deck
	s.open = true
	s.tok_count = 1 // token cell 0 is the nil token; it has no handle
	s.status = "ok"
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	clear(&s.checks)
	before := stats_snapshot(&s.tracker)
	if !apply_action(s, a) {
		return false
	}
	audit_step(s, a, before)
	return true
}

apply_action :: proc(s: ^State, a: Action) -> bool {
	src := pi.deck_source(s.deck)
	s.status = "ok"
	s.out_px = false
	s.out_read = 0
	switch a.op {
	case "publish":
		if !s.open || a.page < 0 || a.page >= PAGES {
			return false
		}
		words: [1]pi.Ocr_Word
		blocks: [1]pi.Ocr_Block
		view := gen_view(a.gen, &words, &blocks)
		s.tracker.cur_serial = a.gen
		switch a.kind {
		case "ok":
		case "invalid":
			words[0].rect = page.Norm_Rect{5, 0, 4, 1} // reversed: fails validation
		case "oom":
			s.tracker.fail_next = true
			s.tracker.injected = false
		case:
			return false
		}
		old_gen := s.cur[a.page]
		err := pi.deck_attach_ocr(s.deck, u32(a.page), view)
		s.tracker.fail_next = false
		s.status = status_of(err)
		published := err.status == .None && err.res == .None
		if published {
			s.published[a.gen] = true
			s.cur[a.page] = a.gen
		}
		mutate_publish(s, a.gen, old_gen, published)
		if a.kind == "oom" && !s.tracker.injected {
			return false // the intended allocator refusal never happened
		}
	case "acquire":
		if !s.open || a.slot < 0 || a.slot >= SLOTS || s.held[a.slot].held {
			return false
		}
		lease, present, res := page.page_source_text_layer(src, u32(a.page))
		if res != .None {
			return false
		}
		if present {
			s.held[a.slot] = Held{lease, true, observed_gen(lease)}
			s.status = "ok"
		} else {
			s.status = "absent"
		}
	case "read":
		if a.slot < 0 || a.slot >= SLOTS || !s.held[a.slot].held {
			return false
		}
		if s.broken[s.held[a.slot].gen] {
			s.out_read = -2 // never dereference a lease whose storage deviated
		} else {
			s.out_read = observed_gen(s.held[a.slot].lease)
		}
	case "release":
		if a.slot < 0 || a.slot >= SLOTS || !s.held[a.slot].held {
			return false
		}
		page.text_layer_lease_release(&s.held[a.slot].lease)
		s.held[a.slot].held = false
	case "cancel":
		if a.tok < 1 || a.tok >= s.tok_count {
			return false
		}
		page.cancel_token_cancel(s.tokens[a.tok])
	case "fresh":
		if s.tok_count >= TOKS {
			return false
		}
		tok, res := page.cancel_token_create()
		if res != .None {
			return false
		}
		s.tokens[s.tok_count] = tok
		s.tok_count += 1
	case "render":
		if !s.open || a.tok < 0 || a.tok >= s.tok_count {
			return false
		}
		width: u32
		switch a.w {
		case 0:
			width = 0
		case 1:
			width = 3
		case 99:
			width = 16385
		case:
			return false
		}
		tok := s.tokens[a.tok] // the zero handle for the nil token
		tokp: ^page.Cancel_Token = nil if a.tok == 0 else &tok
		bm, rerr, res := page.page_source_render(src, u32(a.page), width, 2, tokp)
		switch {
		case res == .Overflow:
			s.status = "overflow"
		case res != .None:
			s.status = "resource"
		case rerr.kind == .Cancelled:
			s.status = "cancelled"
		case rerr.kind == .Page_Out_Of_Range:
			s.status = "range"
		case rerr.kind == .Backend:
			s.status = "backend"
		case:
			s.status = "ok"
		}
		s.out_px = bm.pixels != nil && len(bm.pixels) == 3 * 2 * 4 && bm.pixels[0] == 12 && bm.pixels[1] == 34 && bm.pixels[2] == 56 && bm.pixels[3] == 255
		page.bitmap_destroy(&bm)
		page.render_error_destroy(&rerr)
	case "close":
		if !s.open {
			return false
		}
		s.tracker.cur_serial = 0
		pi.deck_destroy(&s.deck)
		s.open = false
		mutate_close(s)
	case "idle":
	case:
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Negative-control mutants. They are compiled in only by check.py's control builds
// (-define:PAGE_IMAGES_REPLAY_MUTANT=...) and simulate what a production reclamation bug
// would look like to the tracker. The clean build has none of this code.
//   partial_free: after a successful replacement that displaced a still-leased generation,
//                 one of its allocations is reported freed (a partial premature free);
//   failed_leak:  a failed attach leaves one live allocation under its serial;
//   close_leak:   close leaves one live base allocation.

MUTANT :: #config(PAGE_IMAGES_REPLAY_MUTANT, "")

mutate_publish :: proc(s: ^State, gen, old_gen: int, published: bool) {
	when MUTANT == "partial_free" {
		if published && old_gen != 0 {
			for i in 0 ..< SLOTS {
				if s.held[i].held && s.held[i].gen == old_gen {
					st := s.tracker.stats[old_gen]
					st.frees += 1
					st.live_allocs -= 1
					st.live_bytes -= 1
					st.freed_bytes += 1
					s.tracker.stats[old_gen] = st
					return
				}
			}
		}
	} else when MUTANT == "failed_leak" {
		if !published {
			tracker_record(&s.tracker, rawptr(uintptr(0xdead0000 + gen)), 16, gen)
		}
	}
}

mutate_close :: proc(s: ^State) {
	when MUTANT == "close_leak" {
		tracker_record(&s.tracker, rawptr(uintptr(0xdead1000)), 16, 0)
	}
}

// ---------------------------------------------------------------------------
// Per-serial reclamation audit
//
// Every step is audited against the tracker, serial by serial, using only the replay's own
// bookkeeping (actions applied, generations decoded from leases, outcome of each attach):
//   * a successful publication leaves nonzero surviving allocations and bytes, recorded;
//   * while a generation is referenced (held lease or current slot of an open deck) every
//     one of its counters equals the recorded value: a partial free is a premature free;
//   * the step that drops the last reference frees exactly the recorded count and bytes;
//   * a failed attach leaves zero live allocations and bytes under its serial;
//   * every other serial, and the base deck (serial 0), is untouched except by close, which
//     releases all base allocations at once.

stats_snapshot :: proc(t: ^Tracker) -> map[int]Serial_Stats {
	out := make(map[int]Serial_Stats, len(t.stats) + 1, context.temp_allocator)
	for k, v in t.stats {
		out[k] = v
	}
	return out
}

is_referenced :: proc(s: ^State, g: int) -> bool {
	for i in 0 ..< SLOTS {
		if s.held[i].held && s.held[i].gen == g {
			return true
		}
	}
	if s.open {
		for p in 0 ..< PAGES {
			if s.cur[p] == g {
				return true
			}
		}
	}
	return false
}

add_check :: proc(s: ^State, rule, field: string, serial, expected, actual: int) {
	append(&s.checks, Check{rule, field, serial, expected, actual})
}

add_equal :: proc(s: ^State, rule: string, serial: int, want, got: Serial_Stats) {
	add_check(s, rule, "allocs", serial, want.allocs, got.allocs)
	add_check(s, rule, "frees", serial, want.frees, got.frees)
	add_check(s, rule, "live_allocs", serial, want.live_allocs, got.live_allocs)
	add_check(s, rule, "live_bytes", serial, want.live_bytes, got.live_bytes)
	add_check(s, rule, "freed_bytes", serial, want.freed_bytes, got.freed_bytes)
}

// Exactly the generation's recorded survivors were freed in this step.
add_reclaimed_exactly :: proc(s: ^State, rule: string, serial: int, b, af: Serial_Stats) {
	add_check(s, rule, "allocs", serial, b.allocs, af.allocs)
	add_check(s, rule, "live_allocs", serial, 0, af.live_allocs)
	add_check(s, rule, "live_bytes", serial, 0, af.live_bytes)
	add_check(s, rule, "frees_delta", serial, b.live_allocs, af.frees - b.frees)
	add_check(s, rule, "freed_bytes_delta", serial, b.live_bytes, af.freed_bytes - b.freed_bytes)
}

audit_step :: proc(s: ^State, a: Action, before: map[int]Serial_Stats) {
	serials := make(map[int]bool, 16, context.temp_allocator)
	for k in before {
		serials[k] = true
	}
	for k in s.tracker.stats {
		serials[k] = true
	}
	if a.op == "publish" {
		serials[a.gen] = true
	}
	for serial in serials {
		b := before[serial]
		af := s.tracker.stats[serial]
		switch {
		case a.op == "publish" && serial == a.gen:
			if s.status == "ok" {
				add_check(s, "publish", "live_allocs_nonzero", serial, 1, 1 if af.live_allocs > 0 else 0)
				add_check(s, "publish", "live_bytes_nonzero", serial, 1, 1 if af.live_bytes > 0 else 0)
				s.surv[serial] = af
			} else {
				add_check(s, "failed_attach", "live_allocs", serial, 0, af.live_allocs)
				add_check(s, "failed_attach", "live_bytes", serial, 0, af.live_bytes)
			}
		case serial == 0:
			if a.op == "close" {
				add_reclaimed_exactly(s, "close_base", 0, b, af)
				add_check(s, "close_base", "frees_equal_allocs", 0, af.allocs, af.frees)
			} else {
				add_equal(s, "base_unchanged", 0, b, af)
			}
		case:
			surv, known := s.surv[serial]
			switch {
			case !known:
				add_equal(s, "unpublished_unchanged", serial, b, af)
			case is_referenced(s, serial):
				add_equal(s, "leased_unchanged", serial, surv, af)
				if af != surv {
					s.broken[serial] = true
				}
			case b.live_allocs > 0:
				add_reclaimed_exactly(s, "last_drop", serial, b, af)
			case:
				add_equal(s, "reclaimed_stays", serial, b, af)
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Comparison

sorted_ints :: proc(m: map[int]bool, pred: proc(k: int, v: bool, t: ^Tracker) -> bool, t: ^Tracker) -> []int {
	out := make([dynamic]int, 0, 8, context.temp_allocator)
	for k, v in m {
		if pred(k, v, t) {
			append(&out, k)
		}
	}
	return out[:]
}

is_alive :: proc(k: int, v: bool, t: ^Tracker) -> bool {
	return t.stats[k].live_allocs > 0
}

is_reclaimed :: proc(k: int, v: bool, t: ^Tracker) -> bool {
	st, ok := t.stats[k]
	return ok && st.allocs > 0 && st.live_allocs == 0
}

compare_state :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "status", e.status, s.status) && ok
	ok = q.check_field(diffs, "out_px", e.out_px, s.out_px) && ok
	ok = q.check_field(diffs, "out_read", e.out_read, s.out_read) && ok
	ok = q.check_field(diffs, "open", e.open, s.open) && ok
	ok = q.check_field(diffs, "tok_next", e.tok_next, s.tok_count) && ok
	ok = q.check_field(diffs, "bad_frees", int(0), s.tracker.bad_frees) && ok

	// publication ids: alive and reclaimed, derived from the allocation tracker
	actual_alive := sorted_ints(s.published, is_alive, &s.tracker)
	actual_reclaimed := sorted_ints(s.published, is_reclaimed, &s.tracker)
	ok = q.check_set(diffs, "alive", e.alive, actual_alive) && ok
	ok = q.check_set(diffs, "reclaimed", e.reclaimed, actual_reclaimed) && ok

	// per-serial reclamation checks of the step just applied
	for c in s.checks {
		ok = q.check_field(diffs, fmt.tprintf("serial[%d].%s.%s", c.serial, c.rule, c.field), c.expected, c.actual) && ok
	}

	// held leases: content of the generation the trace says each one holds. A lease whose
	// storage was detected as reclaimed or altered is never dereferenced.
	for i in 0 ..< SLOTS {
		held := s.held[i].held
		ok = q.check_field(diffs, fmt.tprintf("leases[%d].held", i), e.leases[i][0] != 0, held) && ok
		if held && e.leases[i][0] != 0 {
			if s.broken[s.held[i].gen] || s.broken[e.leases[i][0]] {
				ok = q.check_field(diffs, fmt.tprintf("leases[%d].readable_gen_%d", i, e.leases[i][0]), true, false) && ok
				continue
			}
			matches := lease_matches(s.held[i].lease, e.leases[i][0])
			ok = q.check_field(diffs, fmt.tprintf("leases[%d].content_is_gen_%d", i, e.leases[i][0]), true, matches) && ok
		}
	}
	// cancellation flags of every token cell (cell 0 is the nil token)
	for i in 1 ..< s.tok_count {
		expected_cancelled := false
		for t in e.toks {
			if t == i {
				expected_cancelled = true
			}
		}
		ok = q.check_field(diffs, fmt.tprintf("toks[%d].cancelled", i), expected_cancelled, page.cancel_token_is_cancelled(s.tokens[i])) && ok
	}
	// metadata and the current layer of every page while the deck is open
	if s.open {
		src := pi.deck_source(s.deck)
		for p in 0 ..< PAGES {
			meta, present := page.page_source_page_meta(src, u32(p))
			ok = q.check_field(diffs, fmt.tprintf("meta[%d].present", p), true, present) && ok
			ok = q.check_field(diffs, fmt.tprintf("meta[%d].has_ocr", p), e.meta[p], meta.kind.has_ocr) && ok
			ok = q.check_field(diffs, fmt.tprintf("meta[%d].size", p), [2]f32{12, 16}, [2]f32{meta.width, meta.height}) && ok
			if s.broken[s.cur[p]] || s.broken[e.cur[p]] {
				ok = q.check_field(diffs, fmt.tprintf("layer[%d].readable_gen_%d", p, e.cur[p]), true, false) && ok
				continue
			}
			lease, has, res := page.page_source_text_layer(src, u32(p))
			ok = q.check_field(diffs, fmt.tprintf("layer[%d].status", p), page.Resource_Error.None, res) && ok
			ok = q.check_field(diffs, fmt.tprintf("layer[%d].present", p), e.cur[p] != 0, has) && ok
			if has && e.cur[p] != 0 {
				ok = q.check_field(diffs, fmt.tprintf("layer[%d].content_is_gen_%d", p, e.cur[p]), true, lease_matches(lease, e.cur[p])) && ok
			}
			page.text_layer_lease_release(&lease)
		}
	}
	return ok
}

// Drain at the end of every trace: release leases and tokens, close the deck, and require
// that nothing is left allocated by any serial.
cleanup :: proc(s: ^State) {
	if !s.started {
		return
	}
	for i in 0 ..< SLOTS {
		if s.held[i].held {
			if !s.broken[s.held[i].gen] {
				page.text_layer_lease_release(&s.held[i].lease)
			}
			s.held[i].held = false
		}
	}
	for i in 1 ..< s.tok_count {
		page.cancel_token_release(&s.tokens[i])
	}
	if s.open {
		s.tracker.cur_serial = 0
		pi.deck_destroy(&s.deck)
		s.open = false
	}
	leaked := 0
	for _, st in s.tracker.stats {
		leaked += st.live_allocs
	}
	_ = leaked
	// A mutant build deliberately corrupts the tracker; its verdict is the per-step audit.
	when MUTANT == "" {
		if leaked != 0 || len(s.tracker.live) != 0 || s.tracker.bad_frees != 0 {
			fmt.eprintfln("replay: tracker not clean at trace end: live=%d entries=%d bad_frees=%d", leaked, len(s.tracker.live), s.tracker.bad_frees)
			os.exit(3)
		}
	}
	for p in s.paths {
		fx.remove_file(p)
		delete(p)
	}
	if s.dir != "" {
		if !fx.remove_dir(s.dir) {
			panic("page-images replay cleanup could not remove its directory")
		}
		delete(s.dir)
	}
	delete(s.tracker.live)
	delete(s.tracker.stats)
	delete(s.published)
	delete(s.surv)
	delete(s.broken)
	delete(s.checks)
	s^ = {}
}

action_name :: proc(a: Action) -> string {
	return a.op
}

driver_init :: proc(s: ^State, a: Action) -> bool {
	return a.op == "init" && apply_init(s, a)
}

driver_step :: proc(s: ^State, a: Action) -> bool {
	return a.op != "init" && apply_step(s, a)
}

main :: proc() {
	d := q.Driver(State, Expected, Action) {
		name            = "page_images",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = driver_init,
		apply_step      = driver_step,
		compare         = compare_state,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(d))
}
