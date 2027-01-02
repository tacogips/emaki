#+build darwin
package main

// Real Odin replay of odin/scan_reader/scan.qnt ITF traces.
//
// Inputs come only from the decoded action fields (op, scenario name, key). Fixtures are
// generated here from the scenario name alone, then every transition runs through the
// PUBLIC production decisions: scan_reader.open, source and close, the page source
// accessors, and the workspace page_step and can_close_scans decisions. Nothing from the
// expected state is copied into the implementation or into an observation.
//
// Observations compared after init and after every step: phase, page count, per-page layer
// presence and text, warning count, current page, visibility, outstanding frames and status.
//
// The sources are compiled into this binary, so isolated copies of the production sources
// can be mutated and replayed by tests/scan_reader/check.py.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "../../page"
import fx "../../page_images/fixtures"
import dec "../../workspace_host/decision"
import scans ".."
import q "../../../vendor/raven/quint-odin"

PAGES :: 3

Action :: struct {
	op, scn, key: string,
}

Expected :: struct {
	phase:       string,
	count:       int,
	layers:      [PAGES]bool,
	nlayers:     int,
	warnings:    int,
	cur:         int,
	visible:     bool,
	outstanding: int,
	status:      string,
}

State :: struct {
	started:     bool,
	base:        string,
	opens:       int,
	source:      scans.Source,
	live:        bool,
	phase:       string,
	warnings:    int,
	cur:         u32,
	visible:     bool,
	outstanding: int,
	status:      string,
	files:       [dynamic]string,
	dirs:        [dynamic]string,
}

Counter :: struct {
	n: int,
}

sink_emit :: proc(user: rawptr, w: scans.Warning) {
	(^Counter)(user).n += 1
}

// ---------------------------------------------------------------------------
// Decoding

get_int :: proc(r: q.Record, name: string) -> (result: int, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_int(v, int)
}

get_bool :: proc(r: q.Record, name: string) -> (result: bool, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_bool(v)
}

get_str :: proc(r: q.Record, name: string, a: mem.Allocator) -> (result: string, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	s := q.expect_string(v) or_return
	return fmt.aprintf("%s", s, allocator = a), {}
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (act: Action, err: q.Decode_Error) {
	act.op = get_str(row, "op", a) or_return
	act.scn = get_str(row, "in_scn", a) or_return
	act.key = get_str(row, "in_key", a) or_return
	return act, {}
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	e.phase = get_str(row, "phase", a) or_return
	e.count = get_int(row, "count") or_return
	e.warnings = get_int(row, "warnings") or_return
	e.cur = get_int(row, "cur") or_return
	e.visible = get_bool(row, "visible") or_return
	e.outstanding = get_int(row, "outstanding") or_return
	e.status = get_str(row, "status", a) or_return
	lv := q.require_field(row, "layers") or_return
	lm := q.expect_map(lv) or_return
	for ent in lm {
		k := q.expect_int(ent.key, int) or_return
		if k < 0 || k >= PAGES {
			return {}, q.Decode_Fault{.Overflow, "layer index", 0}
		}
		e.layers[k] = q.expect_bool(ent.value) or_return
		e.nlayers += 1
	}
	return e, {}
}

// ---------------------------------------------------------------------------
// Independent fixtures. The page text is a function of the file stem only.

RED :: [3]u8{200, 30, 30}

// Concatenated so that literal braces never pass through a format string. text must not
// need JSON escaping.
sidecar :: proc(text: string) -> []u8 {
	parts := [?]string {
		`{"version":1,"page_width":12,"page_height":16,"blocks":[{"text":"`, text,
		`","words":[{"text":"`, text,
		`","rect":[0.1,0.1,0.5,0.2]}]}]}`,
	}
	return bytes(strings.concatenate(parts[:], context.temp_allocator))
}

bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

put :: proc(s: ^State, dir, name: string, data: []u8) -> bool {
	path := fmt.aprintf("%s/%s", dir, name)
	append(&s.files, path)
	return fx.write_file(path, data)
}

make_fixture :: proc(s: ^State, scn: string) -> (dir: string, ok: bool) {
	s.opens += 1
	dir = fmt.aprintf("%s/sr-replay-%d-%s", s.base, s.opens, scn)
	append(&s.dirs, dir)
	if scn == "missing" {
		return dir, true
	}
	if !fx.make_dir(dir) {
		return dir, false
	}
	png := fx.png_solid(12, 16, RED.x, RED.y, RED.z, 255)
	defer delete(png)
	switch scn {
	case "empty":
		ok = put(s, dir, "notes.txt", bytes("not an image"))
	case "one":
		ok = put(s, dir, "solo.PNG", png)
	case "multi":
		ok = put(s, dir, "c.png", png) && put(s, dir, "b.png", png) && put(s, dir, "a.png", png)
		ok = ok && put(s, dir, "a.ocr.json", sidecar("alpha"))
		ok = ok && put(s, dir, "b.ocr.json", bytes("{"))
		ok = ok && put(s, dir, "c.ocr.json", sidecar("gamma"))
	case:
		ok = false
	}
	return dir, ok
}

layer_text :: proc(src: page.Page_Source, index: u32) -> (text: string, present: bool) {
	lease, has, res := page.page_source_text_layer(src, index)
	defer page.text_layer_lease_release(&lease)
	if res != .None || !has || len(lease.layer.blocks) != 1 {
		return "", has
	}
	return fmt.tprintf("%s", lease.layer.blocks[0].text), true
}

// ---------------------------------------------------------------------------
// Applying inputs to the production code

apply_init :: proc(s: ^State, a: Action) -> bool {
	s^ = {}
	s.started = true
	base, dir_err := os.make_directory_temp(fx.env("SCAN_READER_TMP"), "sr-replay-", context.allocator)
	if dir_err != nil {
		return false
	}
	s.base = base
	s.phase = "closed"
	s.status = "ok"
	return a.op == "init"
}

open_status :: proc(e: scans.Error) -> string {
	#partial switch e.status {
	case .Missing:
		return "missing"
	case .Empty:
		return "empty"
	}
	return "other"
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.status = "ok"
	switch a.op {
	case "open":
		if s.live {
			return false
		}
		dir, ok := make_fixture(s, a.scn)
		if !ok {
			return false
		}
		counter: Counter
		src, err := scans.open(dir, {user = &counter, emit = sink_emit})
		defer scans.error_destroy(&err)
		if err.status == .None {
			s.source, s.live, s.phase = src, true, "live"
			s.warnings, s.cur, s.visible, s.outstanding = counter.n, 0, true, 0
		} else {
			s.phase, s.warnings = "failed", 0
			s.cur, s.visible, s.outstanding = 0, false, 0
			s.status = open_status(err)
		}
	case "key":
		if !s.live {
			return false
		}
		count := page.page_source_page_count(scans.source(s.source))
		s.cur = dec.page_step(s.cur, count, a.key == "down")
	case "hide":
		if !s.live {
			return false
		}
		s.visible = false
	case "show":
		if !s.live {
			return false
		}
		s.visible = true
	case "submit":
		if !s.live || !s.visible {
			return false
		}
		s.outstanding += 1
	case "settle":
		if !s.live || s.outstanding == 0 {
			return false
		}
		s.outstanding -= 1
	case "close":
		if !s.live {
			return false
		}
		if !dec.can_close_scans(s.outstanding, 0) {
			s.status = "busy"
			return true
		}
		scans.close(&s.source)
		s.live, s.phase = false, "closed"
		s.warnings, s.cur, s.visible, s.outstanding = 0, 0, false, 0
	case:
		return false
	}
	return true
}

compare_state :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "phase", e.phase, s.phase) && ok
	ok = q.check_field(diffs, "status", e.status, s.status) && ok
	ok = q.check_field(diffs, "warnings", e.warnings, s.warnings) && ok
	ok = q.check_field(diffs, "cur", e.cur, int(s.cur)) && ok
	ok = q.check_field(diffs, "visible", e.visible, s.visible) && ok
	ok = q.check_field(diffs, "outstanding", e.outstanding, s.outstanding) && ok
	count := 0
	src: page.Page_Source
	if s.live {
		src = scans.source(s.source)
		count = int(page.page_source_page_count(src))
	}
	ok = q.check_field(diffs, "count", e.count, count) && ok
	ok = q.check_field(diffs, "layer_count", e.nlayers, count) && ok
	for i in 0 ..< PAGES {
		has := false
		if i < count {
			meta, present := page.page_source_page_meta(src, u32(i))
			ok = q.check_field(diffs, fmt.tprintf("meta[%d].present", i), true, present) && ok
			has = meta.kind.has_ocr
			ok = q.check_field(diffs, fmt.tprintf("meta[%d].size", i), [2]f32{12, 16}, [2]f32{meta.width, meta.height}) && ok
		}
		ok = q.check_field(diffs, fmt.tprintf("layers[%d]", i), e.layers[i], has) && ok
		// Only the three-page scenario has layers. Page text follows the page stem.
		if has {
			want := "alpha" if i == 0 else "gamma"
			text, present := layer_text(src, u32(i))
			ok = q.check_field(diffs, fmt.tprintf("layer[%d].present", i), true, present) && ok
			ok = q.check_field(diffs, fmt.tprintf("layer[%d].text", i), want, text) && ok
		}
	}
	return ok
}

cleanup :: proc(s: ^State) {
	if !s.started {
		return
	}
	if s.live {
		scans.close(&s.source)
	}
	for p in s.files {
		fx.remove_file(p)
		delete(p)
	}
	for d in s.dirs {
		fx.remove_dir(d)
		delete(d)
	}
	delete(s.files)
	delete(s.dirs)
	if s.base != "" {
		if !fx.remove_dir(s.base) {
			panic("scan-reader replay cleanup could not remove its directory")
		}
		delete(s.base)
	}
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
		name            = "scan_reader",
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
