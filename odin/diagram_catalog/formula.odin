// formula.odin: guide operator tokens (formula.rs GuideOp::from_str/as_str) and the name-set
// validation of shape.rs validate_shape. Numeric evaluation is NOT here: dg.evaluate_shape and
// dg.eval_op own fixed-point math, so there is no second evaluator.
package emaki_diagram_catalog

import dg "../diagram"

OP_COUNT :: 17

Op_Token :: struct {
	token: string,
	op:    dg.Guide_Op,
}

// Exact, case-sensitive tokens. No trimming, no infix grammar, no arity restriction.
OP_TOKENS := [OP_COUNT]Op_Token {
	{"*/", .Mul_Div},
	{"+-", .Add_Sub},
	{"+/", .Add_Div},
	{"?:", .If_Else},
	{"abs", .Abs},
	{"at2", .At2},
	{"cat2", .Cat2},
	{"cos", .Cos},
	{"max", .Max},
	{"min", .Min},
	{"mod", .Mod},
	{"pin", .Pin},
	{"sat2", .Sat2},
	{"sin", .Sin},
	{"sqrt", .Sqrt},
	{"tan", .Tan},
	{"val", .Val},
}

// Parses a guide operator token exactly.
parse_op :: proc(token: string) -> (dg.Guide_Op, bool) {
	for e in OP_TOKENS {
		if e.token == token {return e.op, true}
	}
	return .Val, false
}

// The wire token of an operator (inverse of parse_op).
op_token :: proc(op: dg.Guide_Op) -> string {
	for e in OP_TOKENS {
		if e.op == op {return e.token}
	}
	return ""
}

// A guide as decoded from the wire. The operator stays a string until validation so that a
// semantic error cannot preempt a schema error.
Raw_Guide :: struct {
	name: string,
	op:   string,
	args: []dg.Coord,
}

// A sorted set of borrowed names with binary search. Insertion moves the tail.
Name_Set :: struct {
	items: [dynamic]string,
}

name_set_lower_bound :: proc(s: ^Name_Set, name: string) -> (int, bool) {
	lo := 0
	hi := len(s.items)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if s.items[mid] < name {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	found := lo < len(s.items) && s.items[lo] == name
	return lo, found
}

name_set_contains :: proc(s: ^Name_Set, name: string) -> bool {
	_, found := name_set_lower_bound(s, name)
	return found
}

// Returns (newly inserted, no allocation failure).
name_set_insert :: proc(s: ^Name_Set, name: string) -> (inserted: bool, ok: bool) {
	at, found := name_set_lower_bound(s, name)
	if found {return false, true}
	if _, err := append(&s.items, ""); err != nil {return false, false}
	copy(s.items[at + 1:], s.items[at:len(s.items) - 1])
	s.items[at] = name
	return true, true
}

// Outcome of guide validation.
Guide_Fault :: enum u8 {
	None,
	Unknown_Op, // `name` is the operator token
	Unknown_Or_Forward_Reference, // `name` is the variable
	Allocation,
}

// Pure core of validate_shape's gdLst step. `set` must be empty; on return it holds the
// built-ins, every adjustment name and every guide name (when Fault_None).
// For each guide in source order: operator first, then EVERY variable argument left to right
// against the built-ins, adjustments and strictly earlier guide names, then the guide name is
// added.
validate_guides :: proc(
	set: ^Name_Set,
	adjust_names: []string,
	guides: []Raw_Guide,
) -> (
	fault: Guide_Fault,
	name: string,
) {
	for b in dg.BUILTIN_NAMES {
		if _, ok := name_set_insert(set, b); !ok {return .Allocation, ""}
	}
	for a in adjust_names {
		if _, ok := name_set_insert(set, a); !ok {return .Allocation, ""}
	}
	for g in guides {
		if _, ok := parse_op(g.op); !ok {return .Unknown_Op, g.op}
		for arg in g.args {
			if arg.is_var && !name_set_contains(set, arg.name) {
				return .Unknown_Or_Forward_Reference, arg.name
			}
		}
		if _, ok := name_set_insert(set, g.name); !ok {return .Allocation, ""}
	}
	return .None, ""
}

// Pure core of the ahLst step: the first variable coordinate absent from the final set, in the
// listed order for each handle.
first_unknown_handle_ref :: proc(set: ^Name_Set, handles: []dg.Adjust_Handle) -> (string, bool) {
	check :: proc(set: ^Name_Set, c: dg.Coord) -> bool {
		return !(c.is_var && !name_set_contains(set, c.name))
	}
	check_opt :: proc(set: ^Name_Set, m: Maybe(dg.Coord)) -> bool {
		if c, ok := m.?; ok {return check(set, c)}
		return true
	}
	for h in handles {
		switch v in h {
		case dg.Xy_Handle:
			if !check(set, v.x) {return v.x.name, true}
			if !check(set, v.y) {return v.y.name, true}
			if !check_opt(set, v.min_x) {return v.min_x.?.name, true}
			if !check_opt(set, v.max_x) {return v.max_x.?.name, true}
			if !check_opt(set, v.min_y) {return v.min_y.?.name, true}
			if !check_opt(set, v.max_y) {return v.max_y.?.name, true}
		case dg.Polar_Handle:
			if !check(set, v.cx) {return v.cx.name, true}
			if !check(set, v.cy) {return v.cy.name, true}
			if !check(set, v.r) {return v.r.name, true}
			if !check(set, v.ang) {return v.ang.name, true}
			if !check_opt(set, v.min_r) {return v.min_r.?.name, true}
			if !check_opt(set, v.max_r) {return v.max_r.?.name, true}
			if !check_opt(set, v.min_ang) {return v.min_ang.?.name, true}
			if !check_opt(set, v.max_ang) {return v.max_ang.?.name, true}
		case:
		// A nil handle never comes out of the loader.
		}
	}
	return "", false
}
