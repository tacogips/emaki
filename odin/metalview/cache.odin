#+build darwin
package metalview

// Bounded visible-row cache. One Row_Entry owns everything for a document row with one
// content: the source key, the source-to-display map, the shaped text.Line,
// the sprite rasterized from that very line and the gutter label. Entries live on the
// heap so each text.Line keeps a stable address while tables are rebuilt.

import gm "../../vendor/gekko/gpu"
import "base:runtime"
import "core:strconv"
import "core:strings"
import "../document"
import "../editor"
import "../heightmap"
import text "../../vendor/gekko/text"

// Everything a body raster depends on besides the shaped line. `runs` is the exact
// ordered resolved color sequence (display bytes, straight RGBA); when `styled` it is
// owned by the key's entry (exact-size, freed with the entry) and compared by contents,
// never by address. Gutter labels always use plain keys.
Raster_Key :: struct {
	valid:  bool,
	styled: bool,
	rgba:   [4]f32,
	scale:  [2]f64,
	device: rawptr,
	runs:   []text.Color_Run,
}

raster_key_equal :: proc(a, b: Raster_Key) -> bool {
	return(
		a.valid == b.valid &&
		a.styled == b.styled &&
		a.rgba == b.rgba &&
		a.scale == b.scale &&
		a.device == b.device &&
		runs_equal(a.runs, b.runs) \
	)
}

@(private)
raster_key_release :: proc(k: ^Raster_Key, allocator: runtime.Allocator) {
	if len(k.runs) > 0 {
		delete(k.runs, allocator)
	}
	k^ = {}
}

Label :: struct {
	str:         string, // owned one-based row number
	line:        text.Line,
	ready:       bool,
	sprite:      text.Sprite,
	raster:      Raster_Key,
	next_sprite: text.Sprite,
	next_raster: Raster_Key,
	has_next:    bool,
}

Row_Entry :: struct {
	allocator:   runtime.Allocator,
	// shape key
	row:         uint,
	has_lf:      bool, // part of the display policy (CR of CRLF)
	font_gen:    u64,
	size:        f64,
	policy:      u32,
	source:      string, // owned bytes, only when the display text differs from them
	dmap:        Display_Map, // `display` is released once the line is shaped
	line:        text.Line,
	// placement-independent raster, keyed separately
	sprite:      text.Sprite,
	raster:      Raster_Key,
	next_sprite: text.Sprite, // staged replacement, promoted at commit
	next_raster: Raster_Key,
	has_next:    bool,
	label:       Label,
	mark:        u64, // prepare serial that kept this entry at its last commit (eviction)
}

Usage :: struct {
	source, display, stops, sprite, label: int,
}

usage_add :: proc(a, b: Usage) -> Usage {
	return Usage{a.source + b.source, a.display + b.display, a.stops + b.stops, a.sprite + b.sprite, a.label + b.label}
}

usage_sub :: proc(a, b: Usage) -> Usage {
	return Usage{a.source - b.source, a.display - b.display, a.stops - b.stops, a.sprite - b.sprite, a.label - b.label}
}

usage_fits :: proc(u: Usage, l: Limits) -> bool {
	return(
		u.source <= l.max_source_bytes &&
		u.display <= l.max_display_bytes &&
		u.stops <= l.max_stop_bytes &&
		u.sprite <= l.max_sprite_bytes &&
		u.label <= l.max_label_bytes \
	)
}

@(private)
sprite_bytes :: proc(s: ^text.Sprite) -> int {
	return s.width * s.height * 4
}

@(private)
line_bytes :: proc(l: ^text.Line) -> int {
	return len(l.text) + len(l.stops) * size_of(text.Stop) + (len(l.table.bytes) + len(l.table.units)) * size_of(int)
}

entry_usage :: proc(e: ^Row_Entry) -> Usage {
	u: Usage
	u.source = len(e.source)
	u.display = len(e.line.text) + len(e.dmap.pairs) * size_of([2]int)
	// Retained and staged run keys count against the display budget (storage accounting).
	u.display += (len(e.raster.runs) + len(e.next_raster.runs)) * size_of(text.Color_Run)
	u.stops = len(e.line.stops) * size_of(text.Stop)
	u.sprite = sprite_bytes(&e.sprite) + sprite_bytes(&e.next_sprite)
	u.label = len(e.label.str) + line_bytes(&e.label.line) + sprite_bytes(&e.label.sprite) + sprite_bytes(&e.label.next_sprite)
	return u
}

// The exact source bytes this entry was built from.
entry_source :: proc(e: ^Row_Entry) -> string {
	return e.line.text if e.dmap.identity else e.source
}

// Releases everything the entry owns (lines, sprites, maps, source copy) and frees it
// with its creating allocator. Safe on nil and on a partially built entry.
entry_destroy :: proc(e: ^Row_Entry) {
	if e == nil {
		return
	}
	allocator := e.allocator
	text.sprite_destroy(&e.label.sprite)
	text.sprite_destroy(&e.label.next_sprite)
	text.line_destroy(&e.label.line)
	if len(e.label.str) > 0 {
		delete(e.label.str, allocator)
	}
	text.sprite_destroy(&e.sprite)
	text.sprite_destroy(&e.next_sprite)
	raster_key_release(&e.raster, allocator)
	raster_key_release(&e.next_raster, allocator)
	text.line_destroy(&e.line)
	display_map_destroy(&e.dmap)
	if len(e.source) > 0 {
		delete(e.source, allocator)
	}
	free(e, allocator)
}

@(private)
map_text_error :: proc(v: ^View, err: text.Error) -> Error {
	v.last_text = err
	#partial switch err {
	case .Too_Large:
		return .Line_Too_Large
	case .Allocation:
		return .Allocation
	}
	return .Text
}

@(private)
map_display_error :: proc(e: Display_Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_UTF8:
		return .Bad_Input
	case .Too_Large:
		return .Line_Too_Large
	case .Allocation:
		return .Allocation
	}
	return .Bad_Input
}

// Rasterizes `line` and uploads the result into `out` (a zero sprite). The temporary
// bitmap is freed immediately on success and failure. `budget` is the number of sprite
// bytes still available; an over-budget bitmap is released and reported before upload.
@(private)
make_sprite :: proc(
	v: ^View,
	line: ^text.Line,
	rgba: [4]f32,
	out: ^text.Sprite,
	budget: int,
	runs: []text.Color_Run = nil,
) -> Error {
	bm: text.Bitmap
	defer text.bitmap_destroy(&bm)
	// Empty runs use the ordinary raster (also the plaintext fast path).
	if len(runs) == 0 {
		if err := text.rasterize(&bm, line, rgba, v.scale, v.allocator); err != .None {
			return map_text_error(v, err)
		}
	} else {
		if err := text.rasterize_styled(&bm, line, rgba, runs, v.scale, v.allocator); err != .None {
			return map_text_error(v, err)
		}
	}
	if len(bm.pixels) > budget {
		return .Line_Too_Large
	}
	if err := text.upload(out, &v.painter, &bm); err != .None {
		return map_text_error(v, err)
	}
	return .None
}

@(private)
current_raster_key :: proc(v: ^View, rgba: [4]f32) -> Raster_Key {
	return Raster_Key{valid = true, rgba = rgba, scale = v.scale, device = rawptr(gm.borrow_device(v.renderer))}
}

// Sprite bytes still available given what is retained plus staged this attempt.
@(private)
sprite_budget :: proc(v: ^View) -> int {
	return v.limits.max_sprite_bytes - v.usage.sprite - v.stage_extra.sprite
}

@(private)
label_budget :: proc(v: ^View) -> int {
	return max(0, v.limits.max_label_bytes - label_live(v))
}

// Saturating non-negative sum (byte counters never wrap into a passing comparison).
@(private)
sat_add :: proc(a, b: int) -> int {
	x, y := max(a, 0), max(b, 0)
	if x > max(int) - y {
		return max(int)
	}
	return x + y
}

// Peak live label bytes: retained line numbers, staged line numbers and the committed
// marker labels (which stay alive until the staged frame publishes).
@(private)
label_live :: proc(v: ^View) -> int {
	return sat_add(sat_add(v.usage.label, v.stage_extra.label), v.marker_bytes)
}

// v.usage + v.stage_extra + committed marker labels (+ extra), for limit checks.
@(private)
usage_live :: proc(v: ^View, extra: Usage) -> Usage {
	u := usage_add(usage_add(v.usage, v.stage_extra), extra)
	u.label = sat_add(sat_add(sat_add(v.usage.label, v.stage_extra.label), extra.label), v.marker_bytes)
	return u
}

// Brings the entry's sprites up to date for the current color, scale and device,
// staging replacements in next_sprite (promoted only on commit).
@(private)
entry_stage_raster :: proc(v: ^View, e: ^Row_Entry, with_label: bool, runs: []text.Color_Run = nil) -> (err: Error) {
	before := entry_usage(e)
	defer {
		// Budget accounting follows whatever was staged, even on a partial failure.
		v.stage_extra = usage_add(v.stage_extra, usage_sub(entry_usage(e), before))
	}
	want := current_raster_key(v, v.style.text)
	want.runs = runs // borrowed for the comparison only
	want.styled = len(runs) > 0
	if !raster_key_equal(e.raster, want) && !(e.has_next && raster_key_equal(e.next_raster, want)) {
		// Preflight the key's storage before allocating it.
		rbytes, rok := runs_bytes(len(runs))
		if !rok {
			return .Line_Too_Large
		}
		if len(runs) > 0 {
			extra := usage_add(usage_add(v.usage, v.stage_extra), Usage{display = rbytes})
			if !usage_fits(extra, v.limits) {
				return .Over_Budget
			}
		}
		owned, cok := runs_clone(runs, v.allocator)
		if !cok {
			return .Allocation
		}
		if e.has_next {
			text.sprite_destroy(&e.next_sprite)
			raster_key_release(&e.next_raster, e.allocator)
			e.has_next = false
		}
		if serr := make_sprite(v, &e.line, want.rgba, &e.next_sprite, sprite_budget(v), owned); serr != .None {
			if len(owned) > 0 {
				delete(owned, v.allocator)
			}
			return serr
		}
		want.runs = owned
		e.next_raster = want // the key now owns `owned`
		e.has_next = true
		v.stats.uploaded += 1
		if len(owned) > 0 {
			v.stats.styled += 1
		}
	}
	if with_label && e.label.ready {
		lwant := current_raster_key(v, v.style.gutter_text)
		if !raster_key_equal(e.label.raster, lwant) && !(e.label.has_next && raster_key_equal(e.label.next_raster, lwant)) {
			if e.label.has_next {
				text.sprite_destroy(&e.label.next_sprite)
				e.label.has_next = false
			}
			if serr := make_sprite(v, &e.label.line, lwant.rgba, &e.label.next_sprite, label_budget(v)); serr != .None {
				return serr
			}
			e.label.next_raster = lwant
			e.label.has_next = true
			v.stats.label_uploaded += 1
		}
	}
	return .None
}

// Promotes staged sprites. Called only after the scene committed; cannot fail.
@(private)
entry_promote :: proc(e: ^Row_Entry) {
	if e.has_next {
		text.sprite_destroy(&e.sprite)
		raster_key_release(&e.raster, e.allocator)
		e.sprite = e.next_sprite
		e.raster = e.next_raster
		e.next_sprite = {}
		e.next_raster = {}
		e.has_next = false
	}
	if e.label.has_next {
		text.sprite_destroy(&e.label.sprite)
		e.label.sprite = e.label.next_sprite
		e.label.raster = e.label.next_raster
		e.label.next_sprite = {}
		e.label.next_raster = {}
		e.label.has_next = false
	}
}

// Whether the row still ends as when it was shaped: a CR before a line feed displays differently.
@(private)
entry_lf_current :: proc(e: ^Row_Entry, doc: ^document.Document, row: uint) -> bool {
	return e.has_lf == (row + 1 < document.document_line_count(doc))
}

// True when the committed entry may serve `row` again: same row, exact source bytes,
// line-feed policy and font, whatever the engine revision. The raster key is checked
// separately.
@(private)
entry_reusable :: proc(v: ^View, e: ^Row_Entry, row: uint, with_label: bool) -> bool {
	if e == nil || !e.line.ready || e.row != row {
		return false
	}
	if e.font_gen != v.font_gen || e.size != v.size || e.policy != DISPLAY_POLICY {
		return false
	}
	doc := editor.engine_doc(v.eng)
	if !entry_lf_current(e, doc, row) {
		return false
	}
	if entry_source(e) != document.document_line_text(doc, row) {
		return false
	}
	if with_label && !e.label.ready {
		return false
	}
	return true
}

// Builds a new entry for `row`. The entry is appended to v.fresh first so a later
// failure destroys it with the attempt; nothing else is touched.
@(private)
entry_create :: proc(v: ^View, row: uint, with_label: bool) -> (e: ^Row_Entry, err: Error) {
	doc := editor.engine_doc(v.eng)
	ne, nerr := new(Row_Entry, v.allocator)
	if nerr != nil {
		return nil, .Allocation
	}
	ne.allocator = v.allocator
	if _, aerr := append(&v.fresh, ne); aerr != nil {
		free(ne, v.allocator)
		return nil, .Allocation
	}
	e = ne // owned by v.fresh from here on: rollback destroys it
	src := document.document_line_text(doc, row)
	e.row = row
	e.has_lf = row + 1 < document.document_line_count(doc)
	e.font_gen = v.font_gen
	e.size = v.size
	e.policy = DISPLAY_POLICY
	if derr := display_map_init(&e.dmap, src, e.has_lf, v.allocator); derr != .None {
		return e, map_display_error(derr)
	}

	// Preflight every retained product before shaping.
	est := Usage {
		source  = 0 if e.dmap.identity else len(src),
		display = len(e.dmap.display) + len(e.dmap.pairs) * size_of([2]int),
		stops   = len(e.dmap.pairs) * size_of(text.Stop),
	}
	if !usage_fits(usage_add(usage_add(v.usage, v.stage_extra), est), v.limits) {
		return e, .Over_Budget
	}
	if !e.dmap.identity && len(src) > 0 {
		c, cerr := strings.clone(src, v.allocator)
		if cerr != nil {
			return e, .Allocation
		}
		e.source = c
	}
	if lerr := text.line_init_font(&e.line, e.dmap.display, &v.font, v.allocator); lerr != .None {
		return e, map_text_error(v, lerr)
	}
	v.stats.shaped += 1
	// The line now owns its own copy of the display text.
	if len(e.dmap.display) > 0 {
		delete(e.dmap.display, e.dmap.allocator)
		e.dmap.display = ""
	}
	// Each display space in a tab expansion adds a caret stop.
	next_usage := usage_add(v.stage_extra, entry_usage(e))
	if !usage_fits(usage_add(v.usage, next_usage), v.limits) {
		return e, .Over_Budget
	}
	v.stage_extra = next_usage

	if with_label {
		buf: [24]byte
		digits := strconv.write_uint(buf[:], u64(row) + 1, 10)
		lstr, cerr := strings.clone(digits, v.allocator)
		if cerr != nil {
			return e, .Allocation
		}
		e.label.str = lstr
		if usage_fits(usage_live(v, Usage{label = len(lstr)}), v.limits) == false {
			return e, .Over_Budget
		}
		if lerr := text.line_init_font(&e.label.line, e.label.str, &v.font, v.allocator); lerr != .None {
			return e, map_text_error(v, lerr)
		}
		// Re-check with the shaped line's real size so the label budget is never exceeded
		// (label_budget stays non-negative and the sprite check is not misclassified).
		full := Usage{label = len(lstr) + line_bytes(&e.label.line)}
		if !usage_fits(usage_live(v, full), v.limits) {
			return e, .Over_Budget // entry_destroy releases the shaped label line
		}
		e.label.ready = true
		v.stats.label_shaped += 1
		v.stage_extra = usage_add(v.stage_extra, full)
	}
	return e, .None
}

// Row geometry shared by the scene builder, the draw list and the tests. All f32
// arithmetic is that of editor/scene.odin: top = C.top + (line_top - S).
row_band :: proc(hm: ^heightmap.Heightmap, content_top, scroll: f32, row: uint) -> (top, height: f32) {
	return content_top + (heightmap.line_top(hm, row) - scroll), heightmap.text_height(hm, row)
}
