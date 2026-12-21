package main

// Real Odin replay of odin/font_catalog/catalog.qnt ITF traces.
//
// Inputs come only from the decoded action fields (op, in_a). Every transition
// runs through the PUBLIC font_catalog API on a real catalog: from_names,
// replace (including a rejected replacement), destroy, lookup, resolve_list,
// resolve_style, clamp_weight and to_hsla. Nothing from the expected state is
// copied into the implementation.
//
// The driver owns the finite fixture relation between model indices and real
// spellings. It is written here from the model's description and is independent
// of the production tables: snapshots list real family names, lists list real
// CSS strings, and result strings map back to family codes through literal
// tables.
//
// After init and every step the driver compares the operation and its output,
// the model inputs it tracks (catalog index, slot, override, named list, weight,
// italic, color) and all observables of the current style: family code, system
// flag, clamped weight scaled by two, hue in twelfths, saturation and lightness
// in halves and alpha in eighths. A nil catalog and an empty catalog differ
// only through the family code. Memory: state uses context.allocator, which
// run_cli wraps in a tracking allocator, so a leak fails the replay.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import q "../../../vendor/raven/quint-odin"
import fc ".."
import t "../../typography"

VARS := []string{"op", "in_a", "out", "s"}

S_FIELDS := []string{"cat", "slot", "ovr", "named", "wi", "it", "ci", "fam", "sys", "w2", "h12", "s2", "l2", "a8"}

// ---------------------------------------------------------------------------
// Fixture relation.

CAT_NAMES := [8][]string {
	{},
	{"Menlo", "MENLO"},
	{"Georgia", "Menlo", "Helvetica Neue"},
	{"system-ui", "Menlo"},
	{"serif"},
	{"MENLO", "Menlo"},
	{"SF Pro"},
	{"Arial", "Helvetica Neue"},
}

LIST_RAW := [9]string {
	"",
	"MENLO",
	"Monospace",
	"System-UI, menlo",
	"\"Missing\", 'georgia'",
	"SERIF, Menlo",
	"NonExistent",
	"Sans-Serif, serif",
	"SF Pro, Menlo",
}

LOOKUP_QUERY := [10]string{"", "  menlo ", "GEORGIA", "SYSTEM-UI", "Monospace", "Serif", "sans-serif", "sf pro", "helvetica neue", "ARIAL"}

Code :: struct {
	name: string,
	code: int,
}

// Installed spellings (family code is token * 10 + spelling).
INSTALLED := [?]Code{{"Menlo", 10}, {"MENLO", 11}, {"Georgia", 20}, {"system-ui", 30}, {"serif", 50}, {"SF Pro", 70}, {"Helvetica Neue", 80}, {"Arial", 90}}

// First literals returned without a catalog (1000 + list index).
LITERAL := [?]Code {
	{"MENLO", 1001},
	{"Monospace", 1002},
	{"System-UI", 1003},
	{"Missing", 1004},
	{"SERIF", 1005},
	{"NonExistent", 1006},
	{"Sans-Serif", 1007},
	{"SF Pro", 1008},
	{"sans-serif", 1009},
	{"serif", 1010},
	{"monospace", 1011},
}

COLORS := [5][4]f32{{0, 0, 0, 1}, {1, 0, 0, 1}, {0, 1, 0, 1}, {1, 0, 1, 1}, {0.75, 0.25, 0.5, 0.375}}

// ---------------------------------------------------------------------------
// Decoded rows.

Action :: struct {
	op: string,
	a:  int,
}

Obs :: struct {
	cat, slot, ovr, named, wi: int,
	it:                        bool,
	ci, fam:                   int,
	sys:                       bool,
	w2, h12, s2, l2, a8:       int,
}

Expected :: struct {
	op:  string,
	out: int,
	s:   Obs,
}

decode_obs :: proc(v: q.Value) -> (o: Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	o.cat = q.expect_int(q.field_value(rec, "cat"), int) or_return
	o.slot = q.expect_int(q.field_value(rec, "slot"), int) or_return
	o.ovr = q.expect_int(q.field_value(rec, "ovr"), int) or_return
	o.named = q.expect_int(q.field_value(rec, "named"), int) or_return
	o.wi = q.expect_int(q.field_value(rec, "wi"), int) or_return
	o.it = q.expect_bool(q.field_value(rec, "it")) or_return
	o.ci = q.expect_int(q.field_value(rec, "ci"), int) or_return
	o.fam = q.expect_int(q.field_value(rec, "fam"), int) or_return
	o.sys = q.expect_bool(q.field_value(rec, "sys")) or_return
	o.w2 = q.expect_int(q.field_value(rec, "w2"), int) or_return
	o.h12 = q.expect_int(q.field_value(rec, "h12"), int) or_return
	o.s2 = q.expect_int(q.field_value(rec, "s2"), int) or_return
	o.l2 = q.expect_int(q.field_value(rec, "l2"), int) or_return
	o.a8 = q.expect_int(q.field_value(rec, "a8"), int) or_return
	return o, nil
}

decode_action :: proc(row: q.Record, a: runtime.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.a = q.expect_int(q.field_value(row, "in_a"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: runtime.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.out = q.expect_int(q.field_value(row, "out"), int) or_return
	r.s = decode_obs(q.field_value(row, "s")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state.

State :: struct {
	catalog:             fc.Catalog,
	live:                bool, // a catalog object exists (pointer non-nil)
	cat:                 int,
	slot, ovr, named, wi: int,
	it:                  bool,
	ci:                  int,
	op:                  string,
	out:                 int,
	up:                  bool,
}

catalog_pointer :: proc(s: ^State) -> ^fc.Catalog {
	return &s.catalog if s.live else nil
}

installed_code :: proc(name: string) -> int {
	for entry in INSTALLED {
		if entry.name == name {
			return entry.code
		}
	}
	return -1
}

literal_code :: proc(name: string) -> int {
	for entry in LITERAL {
		if entry.name == name {
			return entry.code
		}
	}
	return -1
}

family_code :: proc(have_catalog: bool, family: string, system: bool) -> int {
	if system {
		return 0
	}
	if have_catalog {
		return installed_code(family)
	}
	return literal_code(family)
}

weight_of :: proc(index: int) -> f32 {
	table := [7]f32{0, 100, 599.5, 600, 900, 901, 0}
	if index == 6 {
		return math.inf_f32(1)
	}
	return table[index]
}

spec_of :: proc(s: ^State) -> t.Text_Style_Spec {
	spec := t.text_style(14, weight_of(s.wi))
	spec.italic = s.it
	switch s.slot {
	case 1:
		spec.family = t.Font_Slot{kind = .Sans}
	case 2:
		spec.family = t.Font_Slot{kind = .Serif}
	case 3:
		spec.family = t.Font_Slot{kind = .Mono}
	case 4:
		spec.family = t.Font_Slot{kind = .Named, name = LIST_RAW[s.named]}
	}
	return spec
}

// style_observation runs the public style resolution for the tracked inputs.
style_observation :: proc(s: ^State) -> (fam: int, sys: bool, w2: int, ok: bool) {
	override: string
	pointer: ^string
	if s.ovr >= 0 {
		override = LIST_RAW[s.ovr]
		pointer = &override
	}
	style, status := fc.resolve_style(catalog_pointer(s), spec_of(s), pointer)
	if status != .Ok {
		return 0, false, 0, false
	}
	defer fc.style_destroy(&style)
	fam = family_code(s.live, style.family, style.system)
	return fam, style.system, int(math.round(style.weight * 2)), true
}

// twelfths returns n for a value that is exactly n / unit within 1e-5, else -1.
scaled :: proc(value: f32, unit: f32) -> int {
	n := math.round(value * unit)
	if abs(value * unit - n) > 1e-4 {
		return -1
	}
	return int(n)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	s^ = State {
		cat = -1,
		ovr = -1,
		op  = "init",
		up  = true,
	}
	return true
}

install :: proc(s: ^State, index: int) -> bool {
	if index < 0 || index >= len(CAT_NAMES) {
		return false
	}
	if s.live {
		if fc.replace(&s.catalog, CAT_NAMES[index]) != .Ok {
			return false
		}
	} else {
		catalog, status := fc.from_names(CAT_NAMES[index])
		if status != .Ok {
			return false
		}
		s.catalog = catalog
		s.live = true
	}
	s.cat = index
	return true
}

release :: proc(s: ^State) {
	fc.destroy(&s.catalog)
	fc.destroy(&s.catalog)
	s.live = false
	s.cat = -1
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.up {
		return false
	}
	s.out = 0
	s.op = a.op
	switch a.op {
	case "observe":
		return a.a == 0
	case "set_catalog":
		if a.a < 0 {
			release(s)
			return true
		}
		return install(s, a.a)
	case "release":
		release(s)
	case "fail_replace":
		if !s.live {
			return false
		}
		poisoned := make([dynamic]string, context.temp_allocator)
		append(&poisoned, ..CAT_NAMES[s.cat])
		append(&poisoned, "\xff")
		if fc.replace(&s.catalog, poisoned[:]) != .Invalid_UTF8 {
			return false
		}
		s.out = 1
	case "lookup":
		if a.a < 1 || a.a > 9 {
			return false
		}
		name, found, status := fc.lookup(catalog_pointer(s), LOOKUP_QUERY[a.a])
		if status != .Ok {
			return false
		}
		if found {
			s.out = installed_code(name)
		}
	case "resolve":
		if a.a < 0 || a.a >= len(LIST_RAW) {
			return false
		}
		choice, status := fc.resolve_list(catalog_pointer(s), LIST_RAW[a.a])
		if status != .Ok {
			return false
		}
		defer fc.choice_destroy(&choice)
		s.out = family_code(s.live, choice.family, choice.system)
	case "set_slot":
		if a.a < 0 || a.a > 4 {
			return false
		}
		s.slot = a.a
	case "set_ovr":
		if a.a < -1 || a.a >= len(LIST_RAW) {
			return false
		}
		s.ovr = a.a
	case "set_named":
		if a.a < 0 || a.a >= len(LIST_RAW) {
			return false
		}
		s.named = a.a
	case "set_weight":
		if a.a < 0 || a.a > 6 {
			return false
		}
		s.wi = a.a
	case "set_italic":
		if a.a < 0 || a.a > 1 {
			return false
		}
		s.it = a.a == 1
	case "set_color":
		if a.a < 0 || a.a >= len(COLORS) {
			return false
		}
		s.ci = a.a
	case:
		return false
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "out", e.out, s.out) && ok
	ok = q.check_field(diffs, "cat", e.s.cat, s.cat) && ok
	// Presence: a nil catalog is distinct from an empty one.
	ok = q.check_field(diffs, "present", e.s.cat >= 0, s.live) && ok
	ok = q.check_field(diffs, "slot", e.s.slot, s.slot) && ok
	ok = q.check_field(diffs, "ovr", e.s.ovr, s.ovr) && ok
	ok = q.check_field(diffs, "named", e.s.named, s.named) && ok
	ok = q.check_field(diffs, "wi", e.s.wi, s.wi) && ok
	ok = q.check_field(diffs, "it", e.s.it, s.it) && ok
	ok = q.check_field(diffs, "ci", e.s.ci, s.ci) && ok
	fam, sys, w2, resolved := style_observation(s)
	ok = q.check_field(diffs, "resolved", true, resolved) && ok
	ok = q.check_field(diffs, "fam", e.s.fam, fam) && ok
	ok = q.check_field(diffs, "sys", e.s.sys, sys) && ok
	ok = q.check_field(diffs, "w2", e.s.w2, w2) && ok
	// The italic flag the style carries.
	style, status := fc.resolve_style(catalog_pointer(s), spec_of(s))
	if status == .Ok {
		ok = q.check_field(diffs, "italic", e.s.it, style.italic) && ok
		fc.style_destroy(&style)
	}
	hsla, hstatus := fc.to_hsla(COLORS[s.ci])
	ok = q.check_field(diffs, "color", true, hstatus == .Ok) && ok
	h12 := scaled(hsla[0], 12)
	ok = q.check_field(diffs, "h12", e.s.h12, h12) && ok
	ok = q.check_field(diffs, "s2", e.s.s2, scaled(hsla[1], 2)) && ok
	ok = q.check_field(diffs, "l2", e.s.l2, scaled(hsla[2], 2)) && ok
	ok = q.check_field(diffs, "a8", e.s.a8, scaled(hsla[3], 8)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	fc.destroy(&s.catalog)
	s^ = {}
}

// negative_control proves compare can fail: a tampered expectation of each
// observable must produce a difference.
negative_control :: proc() -> bool {
	s: State
	if !apply_init(&s, Action{op = "init"}) {
		return false
	}
	defer cleanup(&s)
	if !apply_step(&s, Action{op = "set_catalog", a = 1}) || !apply_step(&s, Action{op = "set_slot", a = 3}) {
		return false
	}
	// The baseline is observed, not hardcoded, so a mutated production decision
	// reaches the real field comparison instead of tripping this control.
	fam, sys, w2, resolved := style_observation(&s)
	hsla, hstatus := fc.to_hsla(COLORS[s.ci])
	if !resolved || hstatus != .Ok {
		return false
	}
	good := Expected {
		op = "set_slot",
		out = s.out,
		s = Obs {
			cat = 1,
			slot = 3,
			ovr = -1,
			named = s.named,
			wi = s.wi,
			it = s.it,
			ci = s.ci,
			fam = fam,
			sys = sys,
			w2 = w2,
			h12 = scaled(hsla[0], 12),
			s2 = scaled(hsla[1], 2),
			l2 = scaled(hsla[2], 2),
			a8 = scaled(hsla[3], 8),
		},
	}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	if !compare(&s, good, &diffs) || len(diffs) != 0 {
		return false
	}
	tampered := [?]Expected{good, good, good, good, good, good}
	tampered[0].out = good.out + 1
	tampered[1].s.fam = good.s.fam + 1
	tampered[2].s.sys = !good.s.sys
	tampered[3].s.w2 = good.s.w2 + 100
	tampered[4].s.cat = -1
	tampered[5].s.a8 = good.s.a8 + 1
	for item in tampered {
		clear(&diffs)
		if compare(&s, item, &diffs) || len(diffs) == 0 {
			return false
		}
	}
	return true
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "font_catalog",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	code := q.run_cli(driver)
	// The control runs after the traces so a mutated decision is reported at the
	// first mismatching observation. A passing replay must still pass the control.
	if code == 0 && !negative_control() {
		fmt.eprintln("font_catalog replay: negative control failed to detect a tampered expected field")
		os.exit(2)
	}
	os.exit(code)
}
