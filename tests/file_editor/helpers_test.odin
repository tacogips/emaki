#+test
#+build darwin
package file_editor_tests

import "base:runtime"
import "core:strings"
import "core:testing"
import ed "../../odin/editor"
import fe "../../odin/file_editor"
import fx "fixture"

// A world is one private root, one scripted host and one session.
World :: struct {
	root: string,
	f:    fx.Fixture,
	s:    fe.Session,
	up:   bool,
}

world_begin :: proc(t: ^testing.T, w: ^World) -> bool {
	root, ok := fx.make_root()
	if !testing.expect(t, ok, "cannot create the private test root") {
		return false
	}
	w.root = root
	fx.fixture_init(&w.f)
	return true
}

world_end :: proc(w: ^World) {
	if w.up {
		fe.session_destroy(&w.s)
		w.up = false
	}
	fx.remove_tree(w.root)
	delete(w.root)
	fx.fixture_destroy(&w.f)
}

start :: proc(t: ^testing.T, w: ^World, argv: []string = {}, faults := fe.Faults{}, alloc := context.allocator, map_alloc := runtime.Allocator{}) -> bool {
	cfg := fe.Config {
		root          = w.root,
		cwd           = w.root,
		argv          = argv,
		host          = fx.host_of(&w.f),
		faults        = faults,
		map_allocator = map_alloc,
	}
	err := fe.session_init(&w.s, cfg, alloc)
	if !testing.expect_value(t, err, fe.Error.None) {
		return false
	}
	w.up = true
	return true
}

text_of :: proc(w: ^World) -> string {
	return ed.engine_text(fe.session_engine(&w.s))
}

// append_text edits like a host: the caret goes to the end and the text is typed.
append_text :: proc(t: ^testing.T, w: ^World, text: string) {
	e := fe.session_engine(&w.s)
	n := len(ed.engine_text(e))
	ed.engine_set_selection(e, {uint(n), uint(n)})
	applied, err := ed.engine_insert_text(e, text)
	testing.expect(t, applied && err == .None, "edit was not applied")
	fe.session_sync(&w.s)
}

disk :: proc(w: ^World, rel: string) -> string {
	data, ok := fx.get(w.root, rel)
	if !ok {
		return "<unreadable>"
	}
	return data
}

path_of :: proc(w: ^World, rel: string) -> string {
	return fx.join(w.root, rel)
}

expect_outcome :: proc(t: ^testing.T, out: fe.Outcome, kind: fe.Outcome_Kind, err := fe.Error.None, loc := #caller_location) -> bool {
	good := out.kind == kind && out.err == err
	testing.expectf(t, good, "outcome %v/%v (%s), want %v/%v", out.kind, out.err, out.status, kind, err, loc = loc)
	return good
}

// unchanged compares the observable document state with a snapshot.
Snap :: struct {
	text:  string,
	gen:   u64,
	dirty: bool,
	bound: bool,
	rel:   string,
}

snap :: proc(w: ^World) -> Snap {
	rel, bound := fe.session_path(&w.s)
	return Snap {
		text = strings.clone(text_of(w), context.temp_allocator),
		gen = fe.session_generation(&w.s),
		dirty = fe.session_dirty(&w.s),
		bound = bound,
		rel = strings.clone(rel, context.temp_allocator),
	}
}

expect_snap :: proc(t: ^testing.T, w: ^World, want: Snap, loc := #caller_location) {
	got := snap(w)
	testing.expect_value(t, got, want, loc)
}
